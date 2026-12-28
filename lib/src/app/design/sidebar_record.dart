// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import '../busybooks_glyphs.dart';
import '../path_label.dart';
import 'colors.dart';
import 'header_buttons.dart';
import 'material.dart';
import 'menu_buttons.dart';
import 'native_menu.dart';
import 'rows.dart';
import 'tokens.dart';
import 'tooltip.dart';

typedef BusyBooksSidebarRecordMenuBuilder<T> = List<PopupMenuEntry<T>> Function(
  BuildContext context,
);

/// The interactive record surface used by persistent sidebar lists.
///
/// This is the shared form of the Recent-workspace row: a transparent rounded
/// surface with native hover treatment and, when supplied, one overflow and
/// context-menu action model. Callers can use the standard title/subtitle
/// identity layout or provide domain-specific [content].
class BusyBooksSidebarRecordRow<T> extends StatefulWidget {
  const BusyBooksSidebarRecordRow({
    super.key,
    required this.icon,
    required this.onTap,
    this.title,
    this.subtitle,
    this.pathSubtitle = false,
    this.content,
    this.selected = false,
    this.compact = false,
    this.comfortable = false,
    this.focusNode,
    this.geometryKey,
    this.onFocusChange,
    this.trailing,
    this.onDoubleTap,
    this.semanticsLabel,
    this.tooltip,
    this.menuTooltip,
    this.menuItemsBuilder,
    this.onMenuSelected,
    this.onMenuOpening,
  }) : assert(
         (title == null) != (content == null),
         'Supply either the standard title or custom content.',
       ),
       assert(
         (menuItemsBuilder == null) == (onMenuSelected == null),
         'Menu items and selection handling must be supplied together.',
       ),
       assert(
         menuItemsBuilder == null || menuTooltip != null,
         'Rows with a menu need a tooltip for its trigger.',
       );

  final IconData icon;
  final String? title;
  final String? subtitle;
  final bool pathSubtitle;
  final Widget? content;
  final bool selected, compact, comfortable;
  final FocusNode? focusNode;

  /// Optional measured anchor; the public row key remains its resource identity.
  final GlobalKey? geometryKey;
  final ValueChanged<bool>? onFocusChange;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final String? semanticsLabel;
  final String? tooltip;
  final String? menuTooltip;
  final BusyBooksSidebarRecordMenuBuilder<T>? menuItemsBuilder;
  final ValueChanged<T>? onMenuSelected;
  final VoidCallback? onMenuOpening;

  @override
  State<BusyBooksSidebarRecordRow<T>> createState() =>
      _BusyBooksSidebarRecordRowState<T>();
}

class _BusyBooksSidebarRecordRowState<T>
    extends State<BusyBooksSidebarRecordRow<T>> {
  final _rowKey = GlobalKey();
  late final FocusNode _rowFocusNode;
  BusyBooksMenuSession? _contextMenuSession;
  DateTime? _lastTapAt;

  bool get _hasMenu =>
      widget.menuItemsBuilder != null && widget.onMenuSelected != null;

  @override
  void initState() {
    super.initState();
    _rowFocusNode = FocusNode(debugLabel: 'BusyBooks sidebar record row');
  }

  @override
  void dispose() {
    final session = _contextMenuSession;
    if (session != null) unawaited(session.dismiss());
    _rowFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!_hasMenu || !isBusyBooksContextMenuKeyEvent(event)) {
      return KeyEventResult.ignored;
    }
    unawaited(_showContextMenu());
    return KeyEventResult.handled;
  }

  void _handleTap() {
    final onDoubleTap = widget.onDoubleTap;
    if (onDoubleTap == null) {
      widget.onTap?.call();
      return;
    }
    final now = DateTime.now();
    final previous = _lastTapAt;
    final doubleTap =
        previous != null && now.difference(previous) <= kDoubleTapTimeout;
    _lastTapAt = doubleTap ? null : now;
    widget.onTap?.call();
    if (doubleTap) onDoubleTap();
  }

  Future<void> _showContextMenu([Offset? position]) async {
    if (!_hasMenu || _contextMenuSession != null) return;
    final rowContext = _rowKey.currentContext;
    if (rowContext == null) return;

    final onSelected = widget.onMenuSelected!;
    final items = widget.menuItemsBuilder!(rowContext);
    if (items.isEmpty) return;
    final session = BusyBooksMenuSession();
    setState(() => _contextMenuSession = session);
    widget.onMenuOpening?.call();
    T? action;
    try {
      action = await showBusyBooksMenu<T>(
        context: rowContext,
        anchorPoint: position,
        items: items,
        focusFirst: position == null,
        session: session,
      );
    } finally {
      if (mounted && identical(_contextMenuSession, session)) {
        setState(() => _contextMenuSession = null);
      }
    }
    if (mounted && !session.dismissed && action != null) onSelected(action);
  }

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context);
    final subtitle = widget.subtitle?.trim();
    final customContent = widget.content;
    final horizontal = widget.comfortable
        ? BusyBooksSpacing.md
        : BusyBooksSpacing.sm;
    final menuItems = widget.menuItemsBuilder?.call(context);
    final trailing = menuItems == null || menuItems.isEmpty
        ? widget.trailing
        : BusyBooksMenuButton<T>(
            tooltip: widget.menuTooltip!,
            items: menuItems,
            onSelected: widget.onMenuSelected!,
            triggerBuilder: (context, trigger) => trigger.anchor(
              child: BusyBooksCompactIconButton(
                tooltip: widget.menuTooltip!,
                icon: BusyBooksGlyphs.menuVertical,
                focusNode: trigger.focusNode,
                onPressed: trigger.onPressed == null
                    ? null
                    : () {
                        widget.onMenuOpening?.call();
                        trigger.onPressed!();
                      },
              ),
            ),
          );
    final customRow = customContent == null
        ? null
        : ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: widget.comfortable
                  ? BusyBooksSizes.sidebarComfortableRecordHeight
                  : widget.compact
                  ? BusyBooksSizes.sidebarTreeRowHeight
                  : BusyBooksSizes.sidebarTreeRowHeight * 2,
            ),
            child: Row(
              children: [
                SizedBox(width: horizontal),
                Icon(
                  widget.icon,
                  size: BusyBooksSizes.iconSm,
                  color: colors.mutedForeground,
                ),
                SizedBox(width: horizontal),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: widget.compact
                          ? BusyBooksSpacing.xs
                          : BusyBooksSpacing.sm,
                    ),
                    child: customContent,
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: BusyBooksSpacing.xs),
                  trailing,
                ],
                SizedBox(width: horizontal),
              ],
            ),
          );
    // Standard identities use the same native row layout as other BusyBooks
    // lists. Yaru owns their typography, content spacing and minimum extent.
    final tile = customRow == null
        ? YaruListTile.square(
            leading: Icon(
              widget.icon,
              size: BusyBooksSizes.iconSm,
              color: colors.mutedForeground,
            ),
            title: Text(
              widget.title!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: subtitle == null || subtitle.isEmpty
                ? null
                : busyBooksGroupedRowSubtitle(
                    context,
                    widget.pathSubtitle
                        ? BusyBooksPathLabel(path: subtitle)
                        : Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
            trailing: trailing,
            focusNode: widget.focusNode ?? _rowFocusNode,
            onFocusChange: widget.onFocusChange,
            hoverColor: busyBooksRowHoverColor(context),
            onTap: widget.onTap == null ? null : _handleTap,
          )
        : InkWell(
            hoverColor: busyBooksRowHoverColor(context),
            focusNode: widget.focusNode ?? _rowFocusNode,
            onFocusChange: widget.onFocusChange,
            canRequestFocus: true,
            onTap: widget.onTap == null ? null : _handleTap,
            child: customRow,
          );
    final row = KeyedSubtree(
      key: _rowKey,
      child: Focus(
        onKeyEvent: _handleKeyEvent,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: BusyBooksStroke.hairline,
          ),
          child: Material(
            color: widget.selected || _contextMenuSession != null
                ? busyBooksRowHoverColor(context)
                : BusyBooksLinuxPalette.transparent,
            borderRadius: BorderRadius.circular(BusyBooksRadius.md),
            clipBehavior: Clip.antiAlias,
            child: GestureDetector(
              onSecondaryTapUp: !_hasMenu
                  ? null
                  : (details) {
                      (widget.focusNode ?? _rowFocusNode).requestFocus();
                      unawaited(_showContextMenu(details.globalPosition));
                    },
              child: tile,
            ),
          ),
        ),
      ),
    );
    final semanticRow = Semantics(
      container: true,
      selected: widget.selected,
      button: true,
      label: widget.semanticsLabel,
      enabled: widget.onTap != null,
      onTap: widget.onTap == null ? null : _handleTap,
      child: row,
    );
    final tooltip = widget.tooltip;
    final presented = tooltip == null || tooltip.isEmpty
        ? semanticRow
        : BusyBooksHeaderTooltip(
            message: tooltip,
            excludeFromSemantics: true,
            child: semanticRow,
          );
    return widget.geometryKey == null
        ? presented
        : KeyedSubtree(key: widget.geometryKey, child: presented);
  }
}
