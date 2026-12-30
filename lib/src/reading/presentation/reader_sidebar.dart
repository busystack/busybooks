import 'package:yaru/yaru.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../annotations/application/annotation_commands.dart';
import '../../annotations/domain/annotation_filter.dart';
import '../../annotations/domain/annotation_order.dart';
import '../../annotations/presentation/annotation_actions.dart' as actions;
import '../../annotations/presentation/annotation_presentation.dart';
import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/command_policy.dart';
import '../../platform/app_platform.dart';
import '../../app/command_registry.dart';
import '../../app/localization.dart';
import '../../app/linux/linux_page_frame.dart';
import '../../app/product_actions.dart';
import '../../book_workspace/application/book_sidebar_controller.dart';
import '../../library/domain/annotation_limits.dart';
import '../../library/presentation/collection_screen.dart' show BookRow;
import '../../annotations/application/annotation_drafts.dart';
import '../../book_workspace/presentation/book_navigation.dart';
import '../../workspace/workspace_controller.dart';
import '../application/reader_controller.dart';
import '../domain/publication_outline.dart';
import 'publication_location.dart';

// While editing, a row shows "Unsaved Note". Only membership, failure
// and the with-notes filter depend on a live draft, not every character.
class _DraftRows {
  _DraftRows(AnnotationDraftState state, String bookId)
    : rows = {
        for (final entry in state.drafts.entries)
          if (state.sources[entry.key]?.bookId == bookId)
            entry.key: (
              entry.value.text.trim().isNotEmpty,
              entry.value.error != null,
            ),
      };
  final Map<String, (bool, bool)> rows;
  static const _equality = MapEquality<String, (bool, bool)>();
  @override
  bool operator ==(Object other) =>
      other is _DraftRows && _equality.equals(rows, other.rows);
  @override
  int get hashCode => _equality.hash(rows);
}

String readerPanelLabel(BuildContext c, BookSidebarPanel panel) =>
    switch (panel) {
      BookSidebarPanel.books => c.l10n.books,
      BookSidebarPanel.annotations => c.l10n.annotations,
      BookSidebarPanel.thumbnails => c.l10n.thumbnails,
      _ => c.l10n.outline,
    };
IconData _panelIcon(BookSidebarPanel panel, TextDirection direction) =>
    switch (panel) {
      BookSidebarPanel.books => BusyBooksGlyphs.previewView,
      BookSidebarPanel.annotations => BusyBooksGlyphs.annotations,
      BookSidebarPanel.thumbnails => BusyBooksGlyphs.image,
      _ => BusyBooksGlyphs.indentFor(direction),
    };

class ReadingSidebarHeader extends ConsumerWidget {
  const ReadingSidebarHeader({super.key, required this.bookId});
  final String bookId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final panel = ref.watch(bookSidebarProvider(bookId).select((s) => s.panel));
    final navigation = ref.read(bookSidebarProvider(bookId).notifier);
    final (collection, name, title, thumbnails) = ref.watch(
      workspaceControllerProvider.select(
        (s) => (
          s.workspace?.isBook == false,
          s.workspace?.name,
          s.bookById(bookId)?.title,
          s.bookById(bookId)?.pageBased == true,
        ),
      ),
    );
    final registry = BusyBooksCommandRegistryScope.maybeOf(context);
    final views = [
      for (final view in BookSidebarPanel.values)
        if (view.available(pageBased: thumbnails, collection: collection)) view,
    ];
    final selected = views.contains(panel) ? panel : BookSidebarPanel.outline;
    final contextLine = [
      if (collection && name != null) name,
      if (title != null) title,
    ].where((part) => part.trim().isNotEmpty).join(' · ');
    return BusyBooksSidebarPanelHeader(
      title: readerPanelLabel(context, selected),
      contextLine: contextLine,
      actions: [
        BusyBooksHeaderPopupMenuButton<BookSidebarPanel>(
          key: const ValueKey('reader-sidebar-view-menu'),
          tooltip: context.l10n.sidebarViewMenu,
          tooltipPositionDelegate: (info) =>
              BusyBooksTooltipStyle.positionWithin(context, info),
          icon: _panelIcon(selected, Directionality.of(context)),
          transparent: true,
          borderRadius: BusyBooksRadius.nativeHeaderButton,
          highlightWhenOpen: false,
          itemBuilder: (c) => [
            for (final view in views)
              BusyBooksPopupMenuItem(
                value: view,
                label: readerPanelLabel(c, view),
                icon: _panelIcon(view, Directionality.of(c)),
                checked: selected == view,
                trailingCheck: true,
                shortcut: registry?[view.commandId]?.shortcut?.label,
                gtkAccelerator:
                    registry?[view.commandId]?.shortcut?.gtkAccelerator,
              ),
          ],
          onSelected: (panel) => isIPad && registry != null
              ? registry.execute(panel.commandId)
              : navigation.selectPanel(panel),
        ),
      ],
    );
  }
}

class ReadingSidebarBody extends ConsumerWidget {
  const ReadingSidebarBody({super.key, required this.bookId});
  final String bookId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sidebar = ref.watch(bookSidebarProvider(bookId));
    final navigation = ref.read(bookSidebarProvider(bookId).notifier);
    final panel = navigation.available(sidebar.panel)
        ? sidebar.panel
        : BookSidebarPanel.outline;
    return KeyedSubtree(
      key: ValueKey('$bookId:$panel'),
      child: switch (panel) {
        BookSidebarPanel.books => _BooksPanel(bookId: bookId),
        BookSidebarPanel.annotations => _AnnotationsPanel(bookId: bookId),
        BookSidebarPanel.thumbnails => _ThumbnailPanel(bookId: bookId),
        BookSidebarPanel.outline => _OutlinePanel(bookId: bookId),
      },
    );
  }
}

// BusyMark's selected/hovered rounded tree surface and exact normal row density.
// Larger accessibility text can increase the row instead of clipping its title.
double _rowHeight(BuildContext c) => math.max(
  isIPad ? 44.0 : BusyBooksSizes.sidebarTreeRowHeight,
  MediaQuery.textScalerOf(c)
              .scale(Theme.of(c).textTheme.bodyMedium?.fontSize ?? 14) *
          (isIPad ? 1.55 : 1.0) +
      BusyBooksSpacing.sm,
);

class _SidebarRowSurface extends StatelessWidget {
  const _SidebarRowSurface({
    super.key,
    required this.child,
    this.selected = false,
    this.onTap,
    this.height,
    this.showFocus = false,
    this.canRequestFocus = true,
    this.announceSelection = false,
  });
  final Widget child;
  final bool selected, showFocus, canRequestFocus, announceSelection;
  final VoidCallback? onTap;
  final double? height;
  @override
  Widget build(BuildContext context) => Semantics(
    container: announceSelection,
    selected: announceSelection ? selected : null,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: BusyBooksStroke.hairline),
      child: Material(
        color: selected
            ? busyBooksSelectedBackground(context)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(BusyBooksRadius.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          canRequestFocus: canRequestFocus,
          hoverColor: busyBooksRowHoverColor(context),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: showFocus
                  ? Border.all(
                      color: Theme.of(context).colorScheme.onSurface.withValues(
                        alpha: MediaQuery.highContrastOf(context) ? 1 : .65,
                      ),
                      width: BusyBooksStroke.focus,
                    )
                  : null,
              borderRadius: BorderRadius.circular(BusyBooksRadius.md),
            ),
            child: isIPad && announceSelection
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: height ?? _rowHeight(context),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: child,
                    ),
                  )
                : SizedBox(height: height ?? _rowHeight(context), child: child),
          ),
        ),
      ),
    ),
  );
}

class _SidebarTreeRow extends StatelessWidget {
  const _SidebarTreeRow({
    required this.node,
    required this.expanded,
    required this.selected,
    required this.focused,
    required this.showFocus,
    required this.trailing,
    required this.location,
    required this.onFocus,
    this.onToggle,
    this.onTap,
  });
  final PublicationOutlineNode node;
  final bool expanded, selected, focused, showFocus;
  final Widget trailing;
  final String location;
  final VoidCallback onFocus;
  final VoidCallback? onToggle, onTap;
  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context),
        direction = Directionality.of(context),
        hasChildren = node.children.isNotEmpty;
    final foreground = selected ? colors.foreground : colors.mutedForeground;
    return Semantics(
      key: ValueKey('outline-semantics-${node.id}'),
      container: true,
      selected: selected,
      focusable: true,
      focused: focused,
      expanded: hasChildren ? expanded : null,
      label: node.title,
      value: '${context.l10n.outlineLevel(node.depth + 1)} · $location',
      onTap: onTap,
      onExpand: hasChildren && !expanded ? onToggle : null,
      onCollapse: hasChildren && expanded ? onToggle : null,
      child: ExcludeSemantics(
        child: _SidebarRowSurface(
          selected: selected,
          showFocus: showFocus,
          canRequestFocus: false,
          onTap: () {
            onFocus();
            onTap?.call();
          },
          child: Row(
            children: [
              SizedBox(
                width:
                    BusyBooksSizes.sidebarTreeDepthBase +
                    (isIPad ? math.min(6, node.depth) : node.depth) *
                        BusyBooksSizes.sidebarTreeDepthIndent,
              ),
              SizedBox.square(
                dimension: isIPad ? 44 : BusyBooksSizes.sidebarTreeControl,
                child: hasChildren
                    ? BusyBooksHeaderTooltip(
                        message:
                            '${expanded ? context.l10n.collapseSection : context.l10n.expandSection} · ${node.title}',
                        child: GestureDetector(
                          key: ValueKey('outline-disclosure-${node.id}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            onFocus();
                            onToggle?.call();
                          },
                          child: AnimatedRotation(
                            turns: expanded
                                ? (direction == TextDirection.rtl ? -.25 : .25)
                                : 0,
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : BusyBooksMotion.sidebarExpand,
                            child: Icon(
                              BusyBooksGlyphs.collapsedTreeArrowFor(direction),
                              size: BusyBooksSizes.sidebarTreeArrow,
                              color: foreground,
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              const SizedBox(width: BusyBooksSpacing.xs),
              Expanded(
                child: Text(
                  node.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: colors.foreground),
                ),
              ),
              trailing,
              const SizedBox(width: BusyBooksSpacing.xs),
            ],
          ),
        ),
      ),
    );
  }
}

class _OutlinePanel extends ConsumerStatefulWidget {
  const _OutlinePanel({required this.bookId});
  final String bookId;
  @override
  ConsumerState<_OutlinePanel> createState() => _OutlinePanelState();
}

class _OutlinePanelState extends ConsumerState<_OutlinePanel> {
  late final ScrollController _scroll;
  final _focus = FocusNode(debugLabel: 'Publication outline');
  bool _focused = false;
  bool _keyboardFocus = true;
  int? _revealed;
  PublicationOutline? _visibleOutline;
  Set<String>? _visibleExpansion;
  List<PublicationOutlineNode> _visibleEntries = const [];
  List<PublicationOutlineNode> _visible(
    PublicationOutline outline,
    Set<String> expanded,
  ) {
    if (!identical(outline, _visibleOutline) ||
        !identical(expanded, _visibleExpansion)) {
      _visibleOutline = outline;
      _visibleExpansion = expanded;
      _visibleEntries = outline.visible(expanded);
    }
    return _visibleEntries;
  }

  BookSidebarController get view =>
      ref.read(bookSidebarProvider(widget.bookId).notifier);
  @override
  void initState() {
    super.initState();
    _scroll = ScrollController(
      initialScrollOffset:
          ref.read(bookSidebarProvider(widget.bookId)).scroll['outline'] ?? 0,
    )..addListener(_save);
  }

  void _save() => view.scrolled('outline', _scroll.offset);
  @override
  void dispose() {
    _scroll.removeListener(_save);
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _reveal(int index, double extent) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final top = BusyBooksInsets.sidebarList.top + index * extent,
          position = _scroll.position;
      if (top < position.pixels ||
          top + extent > position.pixels + position.viewportDimension) {
        _scroll.jumpTo(
          (top - position.viewportDimension * .35).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(
      bookSidebarProvider(widget.bookId)
          .select((v) => (v.expanded, v.focusedOutline, v.reveal)),
    );
    final state = ref.watch(readerControllerProvider),
        ui = ref.read(bookSidebarProvider(widget.bookId)),
        outline = ui.outline,
        entries = _visible(outline, ui.expanded),
        reader = ref.read(readerControllerProvider.notifier);
    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(BusyBooksSpacing.lg),
        child: ui.outlineStatus == 'error'
            ? Column(
                children: [
                  Text(context.l10n.outlineFailed),
                  BusyBooksPushButton.standard(
                    onPressed: reader.interactive
                        ? () => reader.reloadOutline(bookId: widget.bookId)
                        : null,
                    child: Text(context.l10n.retry),
                  ),
                ],
              )
            : Text(
                ui.outlineStatus == 'loading'
                    ? context.l10n.loadingOutline
                    : context.l10n.noOutline,
              ),
      );
    }
    final active = outline.visibleAncestor(
      outline.activeAt(
        state.bookId == widget.bookId
            ? state.location
            : {
                'anchor': ref
                    .read(workspaceControllerProvider)
                    .bookById(widget.bookId)
                    ?.anchor,
              },
      ),
      ui.expanded,
    );
    final extent = _rowHeight(context) + BusyBooksStroke.hairline * 2;
    if (_revealed != ui.reveal &&
        ui.revealed['outline'] != ui.reveal &&
        active != null) {
      _revealed = ui.reveal;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) view.acknowledgeReveal('outline', ui.reveal);
      });
      final index = entries.indexWhere((n) => n.id == active);
      if (index >= 0) _reveal(index, extent);
    }
    void focusNode(PublicationOutlineNode node) {
      if (_keyboardFocus) setState(() => _keyboardFocus = false);
      view.focus(node.id);
      _focus.requestFocus();
    }

    void activate(PublicationOutlineNode node) {
      if (node.destination != null) {
        unawaited(_jump(context, ref, widget.bookId, node.destination!));
      }
    }

    final focusedId = entries.any((node) => node.id == ui.focusedOutline)
        ? ui.focusedOutline
        : (active ?? entries.firstOrNull?.id);
    return Focus(
      focusNode: _focus,
      onFocusChange: (focused) => setState(() {
        _focused = focused;
        if (!focused) _keyboardFocus = true;
      }),
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent ||
            HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isAltPressed) {
          return KeyEventResult.ignored;
        }
        if (!_keyboardFocus) setState(() => _keyboardFocus = true);
        final currentState = ref.read(readerControllerProvider);
        final ui = ref.read(bookSidebarProvider(widget.bookId));
        final outline = ui.outline, entries = _visible(outline, ui.expanded);
        if (entries.isEmpty) return KeyEventResult.ignored;
        final active = outline.visibleAncestor(
          outline.activeAt(
            currentState.bookId == widget.bookId
                ? currentState.location
                : {
                    'anchor': ref
                        .read(workspaceControllerProvider)
                        .bookById(widget.bookId)
                        ?.anchor,
                  },
          ),
          ui.expanded,
        );
        final chosen = entries.indexWhere((n) => n.id == ui.focusedOutline);
        var index = chosen < 0
            ? math.max(0, entries.indexWhere((n) => n.id == active))
            : chosen;
        final node = entries[index],
            key = event.logicalKey,
            rtl = Directionality.of(context) == TextDirection.rtl;
        if (key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.arrowUp) {
          index = (index + (key == LogicalKeyboardKey.arrowDown ? 1 : -1))
              .clamp(0, entries.length - 1);
        } else if (key ==
            (rtl
                ? LogicalKeyboardKey.arrowLeft
                : LogicalKeyboardKey.arrowRight)) {
          if (node.children.isNotEmpty && !ui.expanded.contains(node.id)) {
            view.toggle(node.id);
          } else if (node.children.isNotEmpty) {
            index = (index + 1).clamp(0, entries.length - 1);
          }
        } else if (key ==
            (rtl
                ? LogicalKeyboardKey.arrowRight
                : LogicalKeyboardKey.arrowLeft)) {
          if (node.children.isNotEmpty && ui.expanded.contains(node.id)) {
            view.toggle(node.id);
          } else {
            final parent = entries.indexWhere((n) => n.id == node.parentId);
            if (parent >= 0) index = parent;
          }
        } else if (key == LogicalKeyboardKey.home) {
          index = 0;
        } else if (key == LogicalKeyboardKey.end) {
          index = entries.length - 1;
        } else if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.space) {
          activate(node);
          return KeyEventResult.handled;
        } else {
          return KeyEventResult.ignored;
        }
        view.focus(entries[index].id);
        _reveal(index, extent);
        return KeyEventResult.handled;
      },
      child: LayoutBuilder(
        builder: (c, constraints) {
          // Normal rows keep their trailing column inside the sidebar. Extremely
          // deep publication hierarchies retain indentation with horizontal scrolling.
          final depth = entries.fold<int>(0, (n, e) => math.max(n, e.depth));
          final width = math.max(
            constraints.maxWidth,
            depth * BusyBooksSizes.sidebarTreeDepthIndent +
                BusyBooksSizes.sidebarWidth * .6,
          );
          final labelWidth = math.min(
            width * .28,
            MediaQuery.textScalerOf(c).scale(BusyBooksSizes.iconButton * 2),
          );
          return Semantics(
            role: SemanticsRole.list,
            label: context.l10n.outline,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: ListView.builder(
                  key: ValueKey('outline-tree-${widget.bookId}'),
                  controller: _scroll,
                  padding: BusyBooksInsets.sidebarList,
                  itemExtent: extent,
                  itemCount: entries.length,
                  itemBuilder: (c, i) {
                    final node = entries[i], page = node.destination?['page'];
                    final reference =
                        reader.book?.pageBased == true && page is int
                        ? PublicationPageReference.pdf(
                            page,
                            ui.pages,
                            ui.labels,
                          )
                        : PublicationPageReference(label: node.pageLabel);
                    final description = describePublicationPage(
                      c.l10n,
                      reference,
                      grouping: node.destination == null,
                    );
                    return KeyedSubtree(
                      key: ValueKey('outline-row-${node.id}'),
                      child: _SidebarTreeRow(
                        node: node,
                        expanded: ui.expanded.contains(node.id),
                        selected: node.id == active,
                        focused: _focused && node.id == focusedId,
                        showFocus:
                            _focused && _keyboardFocus && node.id == focusedId,
                        location: description,
                        onFocus: () => focusNode(node),
                        onToggle: node.children.isEmpty
                            ? null
                            : () => view.toggle(node.id),
                        onTap: node.destination == null
                            ? null
                            : () => activate(node),
                        trailing: BusyBooksHeaderTooltip(
                          message: description,
                          child: SizedBox(
                            width: labelWidth,
                            child: Text(
                              reference.display,
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(c).textTheme.bodySmall?.copyWith(
                                color: BusyBooksSurfaceColors.of(c)
                                    .mutedForeground,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

abstract class _RetainedPanelState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T> {
  String get bookId;
  String get panel;
  late final ScrollController scroll;
  @override
  void initState() {
    super.initState();
    scroll = ScrollController(
      initialScrollOffset:
          ref.read(bookSidebarProvider(bookId)).scroll[panel] ?? 0,
    )..addListener(saveScroll);
  }

  void saveScroll() => ref
      .read(bookSidebarProvider(bookId).notifier)
      .scrolled(panel, scroll.offset);
  @override
  void dispose() {
    scroll.removeListener(saveScroll);
    scroll.dispose();
    super.dispose();
  }
}

class _BooksPanel extends ConsumerStatefulWidget {
  const _BooksPanel({required this.bookId});
  final String bookId;
  @override
  ConsumerState<_BooksPanel> createState() => _BooksPanelState();
}

class _BooksPanelState extends _RetainedPanelState<_BooksPanel> {
  @override
  String get bookId => widget.bookId;
  @override
  String get panel => 'books';
  @override
  Widget build(BuildContext context) {
    final books = ref.watch(workspaceControllerProvider).books;
    final indices = {
      for (final (index, book) in books.indexed) ValueKey(book.id): index,
    };
    return ListView.builder(
      controller: scroll,
      padding: BusyBooksInsets.sidebarList,
      itemCount: books.length,
      findChildIndexCallback: (key) => indices[key],
      itemBuilder: (c, i) {
        final book = books[i];
        return BookRow(
          key: ValueKey(book.id),
          book: book,
          selected: book.id == bookId,
          onOpen: () => openBook(context, ref, book),
        );
      },
    );
  }
}

class _AnnotationsPanel extends ConsumerStatefulWidget {
  const _AnnotationsPanel({required this.bookId});
  final String bookId;
  @override
  ConsumerState<_AnnotationsPanel> createState() => _AnnotationsPanelState();
}

class _AnnotationsPanelState extends _RetainedPanelState<_AnnotationsPanel> {
  final _recoveryRow = GlobalKey();
  AnnotationOpenRequest? _presentingRecovery;

  Future<void> _presentRecovery(
    AnnotationOpenRequest request,
    double rowOffset,
    ReaderController reader,
  ) async {
    final view = ref.read(bookSidebarProvider(bookId).notifier);
    bool current() =>
        mounted &&
        reader.stateBookId == bookId &&
        reader.ownsAnnotationRecovery(request) &&
        identical(
          ref.read(bookSidebarProvider(bookId)).annotationRecovery,
          request,
        ) &&
        ref
            .read(bookSidebarProvider(bookId))
            .visible(
              isIPad &&
                  MediaQuery.sizeOf(context).width <
                      BusyBooksSizes.workspaceSidebarBreakpoint,
            );
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!current() || !scroll.hasClients) return;
      if (_recoveryRow.currentContext == null) {
        final limits = scroll.position;
        scroll.jumpTo(
          rowOffset.clamp(limits.minScrollExtent, limits.maxScrollExtent),
        );
        await WidgetsBinding.instance.endOfFrame;
      }
      final rowContext = _recoveryRow.currentContext;
      if (!current() || rowContext == null || !rowContext.mounted) return;
      await Scrollable.ensureVisible(rowContext);
      if (!mounted || !current() || !rowContext.mounted) return;
      final row = rowContext.findRenderObject();
      if (row is RenderBox && row.hasSize) {
        reader.recoverAnnotation(
          request.annotation,
          row.localToGlobal(Offset.zero) & row.size,
          Offset.zero & MediaQuery.sizeOf(context),
          editing: request.editing,
        );
      }
    } finally {
      if (mounted) view.finishAnnotationRecovery(request);
      if (identical(_presentingRecovery, request)) _presentingRecovery = null;
    }
  }

  @override
  String get bookId => widget.bookId;
  @override
  String get panel => 'annotations';
  @override
  Widget build(BuildContext context) {
    ref.watch(
      workspaceControllerProvider.select(
        (s) => (
          s.annotations,
          s.bookById(bookId)?.details,
          s.bookById(bookId)?.source,
        ),
      ),
    );
    ref.watch(
      bookSidebarProvider(bookId).select(
        (v) => (
          v.sort,
          v.filter,
          v.withNotes,
          v.selectedAnnotation,
          v.annotationRecovery,
        ),
      ),
    );
    final readerBook = ref.watch(
      readerControllerProvider.select((s) => s.bookId),
    );
    ref.watch(annotationDraftsProvider.select((s) => _DraftRows(s, bookId)));
    final notes = ref.read(annotationDraftsProvider),
        ui = ref.read(bookSidebarProvider(bookId)),
        reader = ref.read(readerControllerProvider.notifier),
        view = ref.read(bookSidebarProvider(bookId).notifier),
        l = context.l10n;
    final book = ref.read(workspaceControllerProvider).bookById(bookId);
    final source = notes.annotationsFor(
      bookId,
      ref.read(workspaceControllerProvider).annotations,
    );
    final annotations =
        source
            .where(
              (a) =>
                  ui.filter.includes(a) &&
                  (!ui.withNotes || notes.effectiveNote(a).trim().isNotEmpty),
            )
            .toList()
          ..sort((a, b) => compareAnnotations(a, b, ui.sort));
    final recovery = ui.annotationRecovery;
    if (LinuxPageFrame.sidebarReadyOf(context) &&
        recovery != null &&
        readerBook == bookId &&
        !identical(_presentingRecovery, recovery)) {
      final index = annotations.indexWhere(
        (a) => a.id == recovery.annotation.id,
      );
      if (index != -1) {
        _presentingRecovery = recovery;
        var offset = BusyBooksInsets.sidebarList.top;
        for (final entry in annotations.take(index)) {
          offset +=
              2 * BusyBooksStroke.hairline +
              _rowHeight(context) *
                  (entry.text.isNotEmpty || notes.drafts.containsKey(entry.id)
                      ? 1.65
                      : 1);
        }
        unawaited(_presentRecovery(recovery, offset, reader));
      }
    }
    return Column(
      children: [
        Padding(
          padding: BusyBooksInsets.sidebarList,
          child: Wrap(
            spacing: BusyBooksSpacing.sm,
            runSpacing: BusyBooksSpacing.sm,
            children: [
              BusyBooksToolbarMenuButton<AnnotationSort>(
                label: l.sort,
                items: [
                  for (final sort in AnnotationSort.values)
                    BusyBooksPopupMenuItem(
                      value: sort,
                      label: switch (sort) {
                        AnnotationSort.bookOrder => l.bookOrder,
                        AnnotationSort.recentlyAdded => l.recentlyAdded,
                        AnnotationSort.type => l.type,
                      },
                      checked: ui.sort == sort,
                      trailingCheck: true,
                    ),
                ],
                onSelected: (sort) {
                  view.sortAnnotations(sort);
                  if (scroll.hasClients) scroll.jumpTo(0);
                },
              ),
              BusyBooksToolbarMenuButton<Object>(
                label: l.filter,
                active: ui.filter != AnnotationTypeFilter.all || ui.withNotes,
                items: [
                  for (final type in AnnotationTypeFilter.values)
                    if (type != AnnotationTypeFilter.highlights ||
                        book?.comic != true ||
                        source.any(type.includes))
                      BusyBooksPopupMenuItem<Object>(
                        value: type,
                        label: annotationFilterLabel(context, type),
                        checked: ui.filter == type,
                        trailingCheck: true,
                      ),
                  const PopupMenuDivider(),
                  BusyBooksPopupMenuItem<Object>(
                    value: !ui.withNotes,
                    label: l.withNotes,
                    checked: ui.withNotes,
                    trailingCheck: true,
                    mutuallyExclusive: false,
                  ),
                ],
                onSelected: (value) {
                  if (value is AnnotationTypeFilter) view.filter(type: value);
                  if (value is bool) view.filter(withNotes: value);
                  if (scroll.hasClients) scroll.jumpTo(0);
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: scroll,
            padding: BusyBooksInsets.sidebarList,
            itemCount: math.max(1, annotations.length),
            itemBuilder: (c, i) {
              if (annotations.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(BusyBooksSpacing.lg),
                  child: Text(
                    source.isEmpty ? l.noAnnotations : l.noFilteredAnnotations,
                  ),
                );
              }
              final a = annotations[i];
              final hasNote = notes.effectiveNote(a).trim().isNotEmpty;
              final draft = notes.drafts[a.id];
              final page = a.anchor['page'];
              final refText = page is int && book?.format == 'pdf'
                  ? describePublicationPage(
                      l,
                      PublicationPageReference.pdf(page, ui.pages, ui.labels),
                    )
                  : annotationReference(
                      c,
                      a,
                      book: ref
                          .read(workspaceControllerProvider)
                          .bookById(bookId),
                    );
              final region = isIPad && a.kind == AnnotationKind.region;
              final title = region
                  ? l.region
                  : a.text.isEmpty
                  ? refText
                  : annotationPreview(a.text);
              final subtitle = draft?.error != null
                  ? l.noteSaveFailed
                  : draft != null
                  ? l.unsavedNote
                  : isIPad && hasNote
                  ? annotationPreview(notes.effectiveNote(a))
                  : title == refText
                  ? null
                  : refText;
              return _SidebarRowSurface(
                key: ValueKey('annotation-row-${a.id}'),
                selected: ui.selectedAnnotation == a.id,
                announceSelection: true,
                height: _rowHeight(c) * (subtitle == null ? 1 : 1.65),
                onTap: () {
                  view.selectAnnotation(a.id);
                  if (isIPad) {
                    unawaited(
                      showAnnotations(context, ref, bookId, annotationId: a.id),
                    );
                    return;
                  }
                  unawaited(
                    _jump(context, ref, bookId, a.anchor, annotationId: a.id),
                  );
                },
                child: Padding(
                  key: a.id == recovery?.annotation.id ? _recoveryRow : null,
                  padding: const EdgeInsetsDirectional.only(
                    start: BusyBooksSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        switch (a.kind) {
                          AnnotationKind.bookmark => BusyBooksGlyphs.bookmark,
                          AnnotationKind.region => BusyBooksGlyphs.selectAll,
                          AnnotationKind.highlight => BusyBooksGlyphs.edit,
                        },
                        size: BusyBooksSizes.iconSm,
                        semanticLabel: isIPad && !region
                            ? annotationTypeLabel(c, a.kind)
                            : null,
                        color: annotationHighlightColor(a.color),
                      ),
                      const SizedBox(width: BusyBooksSpacing.sm),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(c).textTheme.bodyMedium,
                            ),
                            if (subtitle != null)
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(c).textTheme.bodySmall
                                    ?.copyWith(
                                      color: BusyBooksSurfaceColors.of(c)
                                          .mutedForeground,
                                    ),
                              ),
                          ],
                        ),
                      ),
                      if (hasNote)
                        Semantics(
                          label: l.note,
                          child: Icon(
                            BusyBooksGlyphs.blockquote,
                            size: BusyBooksSizes.iconSm,
                            color: BusyBooksSurfaceColors.of(c).mutedForeground,
                          ),
                        ),
                      BusyBooksHeaderPopupMenuButton<String>(
                        tooltip: l.moreActions,
                        icon: BusyBooksGlyphs.menuVertical,
                        itemBuilder: (_) => [
                          BusyBooksPopupMenuItem(
                            value: 'edit',
                            label: hasNote ? l.editNote : l.addNote,
                          ),
                          if (a.kind != AnnotationKind.bookmark)
                            for (final color in AnnotationColor.values)
                              BusyBooksPopupMenuItem(
                                value: color.name,
                                label: annotationColorLabel(l, color),
                                icon: isIPad
                                    ? BusyBooksGlyphs.checkedBox
                                    : null,
                                iconColor: isIPad
                                    ? annotationHighlightColor(color)
                                    : null,
                                checked: color == a.color,
                                trailingCheck: true,
                              ),
                          BusyBooksPopupMenuItem(
                            value: 'delete',
                            destructive: true,
                            label: l.delete,
                          ),
                        ],
                        onSelected: (action) async {
                          try {
                            if (action == 'edit') {
                              await showAnnotations(
                                context,
                                ref,
                                bookId,
                                annotationId: a.id,
                                editNote: true,
                              );
                            } else if (action == 'delete') {
                              await actions.deleteAnnotation(context, ref, a);
                            } else {
                              await ref
                                  .read(annotationCommandsProvider)
                                  .changeColor(a, action);
                            }
                          } catch (error) {
                            if (c.mounted) await showError(c, error);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ThumbnailPanel extends ConsumerStatefulWidget {
  const _ThumbnailPanel({required this.bookId});
  final String bookId;
  @override
  ConsumerState<_ThumbnailPanel> createState() => _ThumbnailPanelState();
}

class _ThumbnailPanelState extends _RetainedPanelState<_ThumbnailPanel> {
  @override
  String get bookId => widget.bookId;
  @override
  String get panel => 'thumbnails';
  double _extent = 0;
  bool _queued = false;
  int? _reveal;
  @override
  void saveScroll() {
    super.saveScroll();
    _schedule();
  }

  void _schedule() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || !scroll.hasClients || _extent <= 0) return;
      final reader = ref.read(readerControllerProvider.notifier),
          state = ref.read(readerControllerProvider);
      if (state.bookId != bookId ||
          !reader.interactive ||
          !ref
              .read(bookSidebarProvider(bookId))
              .visible(
                isIPad &&
                    MediaQuery.sizeOf(context).width <
                        BusyBooksSizes.workspaceSidebarBreakpoint,
              ) ||
          ref.read(bookSidebarProvider(bookId)).panel !=
              BookSidebarPanel.thumbnails) {
        return;
      }
      final start = math.max(0, (scroll.offset / _extent).floor() - 1),
          end = math.min(
            state.pages,
            ((scroll.offset + scroll.position.viewportDimension) / _extent)
                    .ceil() +
                1,
          );
      reader.requestThumbnailWindow(
        Iterable.generate(math.max(0, end - start), (i) => start + i),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(bookSidebarProvider(bookId).select((v) => v.reveal));
    final state = ref.watch(readerControllerProvider),
        ui = ref.read(bookSidebarProvider(bookId)),
        reader = ref.read(readerControllerProvider.notifier),
        l = context.l10n;
    if (ui.pages == 0) {
      return Padding(
        padding: const EdgeInsets.all(BusyBooksSpacing.lg),
        child: Text(l.thumbnailUnavailable),
      );
    }
    final Map? currentAnchor = state.bookId == bookId
        ? (state.location['anchor'] as Map?)
        : ref.read(workspaceControllerProvider).bookById(bookId)?.anchor;
    final current = currentAnchor?['page'] as int?;
    _extent =
        BusyBooksSizes.sidebarWidth * .55 +
        _rowHeight(context) +
        BusyBooksSpacing.md * 2;
    if (_reveal != ui.reveal && ui.revealed[panel] != ui.reveal) {
      _reveal = ui.reveal;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !scroll.hasClients || current == null) return;
        if (!ui.scroll.containsKey(panel) || ui.revealed[panel] != ui.reveal) {
          scroll.jumpTo(
            (current * _extent).clamp(
              scroll.position.minScrollExtent,
              scroll.position.maxScrollExtent,
            ),
          );
        }
        ref
            .read(bookSidebarProvider(bookId).notifier)
            .acknowledgeReveal(panel, ui.reveal);
        _schedule();
      });
    }
    _schedule();
    return ListView.builder(
      key: ValueKey('page-previews-$bookId'),
      controller: scroll,
      itemExtent: _extent,
      padding: BusyBooksInsets.sidebarList,
      itemCount: ui.pages,
      itemBuilder: (c, i) {
        final preview = state.bookId == bookId ? state.thumbnails[i] : null,
            error = state.bookId == bookId ? state.thumbnailErrors[i] : null,
            reference = PublicationPageReference.pdf(i, ui.pages, ui.labels),
            description = describePublicationPage(l, reference);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: BusyBooksSpacing.sm),
          child: Semantics(
            selected: current == i,
            label: description,
            button: true,
            child: _SidebarRowSurface(
              selected: current == i,
              height: _extent - BusyBooksSpacing.md,
              onTap: () => _jump(context, ref, bookId, {'page': i}),
              child: Column(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(BusyBooksSpacing.sm),
                      child: preview != null
                          ? Image.memory(
                              preview.bytes,
                              fit: BoxFit.contain,
                              cacheWidth: preview.width.round(),
                              semanticLabel: description,
                              errorBuilder: (c, _, _) => BusyBooksActionRow(
                                title: l.thumbnailFailed,
                                onTap: () => reader.retryThumbnail(
                                  i,
                                  bookId: widget.bookId,
                                ),
                              ),
                            )
                          : error != null
                          ? Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(error, textAlign: TextAlign.center),
                                BusyBooksPushButton.standard(
                                  onPressed: () => reader.retryThumbnail(
                                    i,
                                    bookId: widget.bookId,
                                  ),
                                  child: Text(l.retry),
                                ),
                              ],
                            )
                          : !reader.interactive
                          ? Center(child: Text(l.searchNeedsReading))
                          : const Center(
                              child: SizedBox.square(
                                dimension: BusyBooksSizes.iconButton,
                                child: YaruCircularProgressIndicator(),
                              ),
                            ),
                    ),
                  ),
                  BusyBooksHeaderTooltip(
                    message: description,
                    child: Text(
                      '${l.page} ${reference.display}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(c).textTheme.bodySmall?.copyWith(
                        color: BusyBooksSurfaceColors.of(c).mutedForeground,
                      ),
                    ),
                  ),
                  const SizedBox(height: BusyBooksSpacing.sm),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> _jump(
  BuildContext context,
  WidgetRef ref,
  String bookId,
  Map<String, dynamic> anchor, {
  String? annotationId,
}) => openReading(
  context,
  ref,
  bookId,
  anchor: anchor,
  annotationId: annotationId,
);
