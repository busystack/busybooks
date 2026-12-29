// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.

import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import '../../platform/app_platform.dart';
import 'colors.dart';
import 'material.dart';
import 'tokens.dart';
import 'tooltip.dart';

/// Shared sidebar surface and reading-direction boundary.
class BusyBooksSidebarSurface extends StatelessWidget {
  const BusyBooksSidebarSurface({
    super.key,
    required this.child,
    this.showEndBorder = true,
  });

  final Widget child;
  final bool showEndBorder;

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context);
    return Material(
      color: colors.sidebar,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: !showEndBorder
              ? null
              : BorderDirectional(
                  end: BorderSide(
                    color: colors.sidebarBorder,
                    width: BusyBooksStroke.hairline,
                  ),
                ),
        ),
        child: child,
      ),
    );
  }
}

class BusyBooksSidebarPanelHeader extends StatelessWidget {
  const BusyBooksSidebarPanelHeader({
    super.key,
    required this.title,
    this.contextLine,
    this.actions = const [],
  });

  final String title;
  final String? contextLine;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final details = contextLine?.trim();
    return Padding(
      padding: BusyBooksInsets.sidebarHeader,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: BusyBooksSizes.iconButton,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: text.bodyMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                for (final action in actions) ...[
                  const SizedBox(width: BusyBooksSpacing.xs),
                  action,
                ],
              ],
            ),
          ),
          if (details != null && details.isNotEmpty) ...[
            const SizedBox(height: BusyBooksSpacing.xs),
            BusyBooksHeaderTooltip(
              message: details,
              excludeFromSemantics: true,
              child: Text(
                details,
                style: text.bodySmall?.copyWith(
                  color: BusyBooksSurfaceColors.of(context).mutedForeground,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A GTK-style navigation list for a persistent desktop sidebar.
class BusyBooksSidebarNavigation extends StatelessWidget {
  const BusyBooksSidebarNavigation({
    super.key,
    required this.children,
    this.surfaceColor,
    this.footer,
  });

  final List<Widget> children;
  final Color? surfaceColor;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = BusyBooksSurfaceColors.of(context);
    final masterDetailTheme = YaruMasterDetailTheme.of(context);
    final indices = {
      for (final (index, child) in children.indexed)
        if (child.key case final key?) key: index,
    };
    final list = ListView.separated(
      padding: BusyBooksInsets.sidebarList,
      itemCount: children.length,
      findItemIndexCallback: (key) => indices[key],
      itemBuilder: (context, index) => children[index],
      separatorBuilder: (context, index) => SizedBox(
        height: masterDetailTheme.tileSpacing ?? BusyBooksSpacing.xxs,
      ),
    );

    return Theme(
      data: theme.copyWith(
        listTileTheme: theme.listTileTheme.copyWith(
          selectedColor: colors.foreground,
          selectedTileColor: Color.alphaBlend(
            colors.control,
            surfaceColor ?? colors.sidebar,
          ),
          tileColor: Colors.transparent,
          iconColor: colors.mutedForeground,
          textColor: colors.foreground,
          titleTextStyle: theme.textTheme.bodyMedium,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: BusyBooksSpacing.sm,
          ),
          horizontalTitleGap: BusyBooksSpacing.sm,
          minVerticalPadding: 0,
          minLeadingWidth: BusyBooksSizes.iconSm,
          minTileHeight: isIPad ? 44 : BusyBooksSizes.sidebarRowHeight,
          visualDensity: VisualDensity.standard,
          titleAlignment: ListTileTitleAlignment.center,
        ),
      ),
      child: footer == null
          ? list
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: list),
                Padding(padding: BusyBooksInsets.sidebarList, child: footer),
              ],
            ),
    );
  }
}

/// A selectable row for [BusyBooksSidebarNavigation].
class BusyBooksSidebarNavigationTile extends StatelessWidget {
  const BusyBooksSidebarNavigationTile({
    super.key,
    this.selected = false,
    required this.leading,
    required this.title,
    required this.onTap,
  });

  final bool selected;
  final Widget leading;
  final Widget title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return YaruMasterTile(
      selected: selected,
      leading: IconTheme.merge(
        data: const IconThemeData(size: BusyBooksSizes.iconSm),
        child: leading,
      ),
      title: title,
      onTap: onTap,
    );
  }
}
